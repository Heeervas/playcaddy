-- Run after src/main.lua in the same chunk (no file access in the sandbox).
-- run_test(n) runs one test, so each gets a full step budget like a real call.
local tests, passed, calls, store, folders, denied, custom_reply, library = {}, 0
local GAME = '3f2504e0-4f89-11d3-9a0c-0305e82c3301'
local GAME2 = '4f2504e0-4f89-11d3-9a0c-0305e82c3302'
local ROOT = 'games/' .. GAME

function host_call(method, raw)
    local p = decode(raw)
    calls[method] = calls[method] or {}
    table.insert(calls[method], p)
    if method == denied then error('rejected') end
    if custom_reply then
        local override = custom_reply(method, p)
        if override ~= nil then return override end
    end
    if method == 'kv.get' then return encode({value = store[p.key]}) end
    if method == 'kv.set' then store[p.key] = p.value end
    if method == 'games.query' then return library(p) end
    if method == 'fs.read' then
        assert(p.scope == 'extra-metadata' and p.op == 'list_dir')
        return folders[p.path] or '{"exists":false}'
    end
    return '{"ok":true}'
end

local function test(name, fn) tests[#tests + 1] = {name, fn} end

function run_test(n)
    if not tests[n] then return nil end
    calls, store, denied, custom_reply = {}, {}, nil, nil
    folders = {[ROOT] = [=[{"entries":[
        {"name":"logo.png","size":900,"modified":1},{"name":"VideoTrailer.mp4","size":5000,"modified":1},
        {"name":"VideoMicrotrailer.mp4","size":400,"modified":1},{"name":"Music Files","is_dir":true},
        {"name":"notes.txt","size":3},{"name":"SplashScreen.mp4","size":3}]}]=],
        [ROOT .. '/Music Files'] = '{"entries":[{"name":"b.mp3","size":8,"modified":1},{"name":"a.ogg","size":8,"modified":1}]}'}
    library = function() return '{"games":[{"id":7,"legacy_guid":"' .. GAME .. '"}]}' end
    tests[n][2]()
    assert(not calls['http.request'] and not calls['fs.write'] and not calls['launch.request'])
    passed = passed + 1
    print('ok - ' .. tests[n][1])
    return passed
end

local function scan() return decode(job_run('{"kind":"extra-metadata.scan","job_id":4,"payload":{"game_id":7}}')) end
local function imports() return calls['media.import'] or {} end

test('index and import every recognised file', function()
    assert(decode(initialize('{}')).protocol == 1 and decode(shutdown('{}')).ok)
    local result = decode(action_invoke('{"action":"extra-metadata.scan","game_id":7}'))
    assert(result.ok and result.found == 5 and result.imported == 5 and result.rejected == 0)
    local roles, keys = {}, {}
    for i, item in ipairs(imports()) do
        roles[i] = item.role
        assert(item.replace_policy == 'atomic_new_file' and item.scope == 'extra-metadata' and not item.url)
        assert(not keys[item.idempotency_key])
        keys[item.idempotency_key] = true
    end
    assert(table.concat(roles, ' ') == 'logo trailer microtrailer soundtrack soundtrack')
    assert(imports()[1].path == ROOT .. '/logo.png' and imports()[4].path == ROOT .. '/Music Files/a.ogg')
end)

test('an unchanged folder costs no imports, a changed file is imported again', function()
    scan()
    assert(scan().unchanged == 5 and #imports() == 5)
    folders[ROOT] = folders[ROOT]:gsub('"size":900,"modified":1', '"size":900,"modified":2')
    assert(scan().imported == 1 and #imports() == 6)
    assert(imports()[1].idempotency_key ~= imports()[6].idempotency_key)
    action_invoke('{"action":"extra-metadata.scan","game_id":7}')
    assert(#imports() == 11)
end)

test('badges show what the last scan found and drop deleted files', function()
    local request = '{"slot":"game.badges","game_id":7}'
    assert(ui_resolve(request) == 'null')
    scan()
    local badges = decode(ui_resolve(request)).payload.badges
    assert(#badges == 4 and badges[1].label == 'Logo' and badges[4].label == 'Soundtrack')
    folders[ROOT] = '{"entries":["Logo.png"]}'
    scan()
    assert(#decode(ui_resolve(request)).payload.badges == 1)
    folders = {}
    assert(scan().found == 0 and ui_resolve(request) == 'null')
end)

test('refused, 404 or null media.import replies are never marked imported', function()
    denied = 'media.import'
    local result = scan()
    assert(not result.ok and result.error == 'import_failed' and result.failed == 5)
    denied = nil
    for _, bad_reply in ipairs({'{"status_code":404}', 'null'}) do
        custom_reply = function(method)
            if method == 'media.import' then return bad_reply end
        end
        result = scan()
        assert(not result.ok and result.error == 'import_failed' and result.failed == 5 and result.imported == 0, bad_reply)
        for _, f in ipairs(store['index:7'].files) do assert(f.imported == false) end
    end
    custom_reply = nil
    assert(scan().imported == 5)
end)

test('contradictory media.import replies are rejected', function()
    for _, bad_reply in ipairs({'{"id":false}', '{"id":0,"accepted":false,"imported":false}',
        '{"ok":true,"imported":false}'}) do
        custom_reply = function(method)
            if method == 'media.import' then return bad_reply end
        end
        local result = scan()
        assert(not result.ok and result.error == 'import_failed' and result.failed == 5 and result.imported == 0, bad_reply)
    end
end)

test('wrong-method media.import and stored=false/true on kv.set are enforced', function()
    for _, bad_reply in ipairs({'{"game_id":7}', '{"game_id":7,"success":false}'}) do
        custom_reply = function(method)
            if method == 'media.import' then return bad_reply end
        end
        local result = scan()
        assert(not result.ok and result.error == 'import_failed' and result.failed == 5 and result.imported == 0, bad_reply)
    end
    custom_reply = function(method)
        if method == 'kv.set' then return '{"ok":true,"stored":false}' end
    end
    assert(scan().error == 'index_failed')
    custom_reply = function(method, p)
        if method == 'kv.set' then store[p.key] = p.value return '{"stored":true}' end
    end
    assert(scan().ok)
end)

test('an unreadable or partial folder never erases the index', function()
    scan()
    folders[ROOT] = '{"entries":[],"truncated":true}'
    assert(scan().error == 'partial_listing')
    denied = 'fs.read'
    assert(scan().error == 'read_failed' and #store['index:7'].files == 5)
end)

test('reparse/symlink Music Files, non-dir Music Files, shell chars and reserved names are rejected', function()
    folders[ROOT] = [=[{"entries":[
        {"name":"Logo.png","size":0},{"name":"VideoTrailer.mp4","size":9,"is_reparse":true},
        {"name":"VideoMicrotrailer.mp4","size":999999999999},{"name":"../Logo.png","size":5},
        {"name":"theme.mp3:x","size":5},null,"theme.exe",
        {"name":"Music Files","is_dir":true,"is_reparse":true}]}]=]
    local result = scan()
    assert(result.found == 0 and result.rejected == 4 and not calls['media.import'])
    -- Must NEVER descend into reparse/symlink Music Files!
    assert(#calls['fs.read'] == 1)
    -- Also reject is_symlink=true and is_dir=false for Music Files.
    calls['fs.read'] = nil
    folders[ROOT] = '{"entries":[{"name":"Music Files","is_dir":true,"is_symlink":true}]}'
    result = scan()
    assert(result.rejected == 1 and #calls['fs.read'] == 1)
    calls['fs.read'] = nil
    folders[ROOT] = '{"entries":[{"name":"Music Files","is_dir":false}]}'
    result = scan()
    assert(result.found == 0 and #calls['fs.read'] == 1)
    -- Reject reserved Windows device names, shell metacharacters, .., and control chars inside Music Files.
    folders[ROOT] = '{"entries":[{"name":"Music Files","is_dir":true}]}'
    folders[ROOT .. '/Music Files'] = [=[{"entries":[
        {"name":"aux.mp3","size":8,"modified":1},{"name":"nul.png","size":8,"modified":1},
        {"name":"CON.mp3","size":8,"modified":1},{"name":"COM1.ogg","size":8,"modified":1},
        {"name":"LPT9.flac","size":8,"modified":1},{"name":"conin$.mp3","size":8,"modified":1},
        {"name":"COM¹.ogg","size":8,"modified":1},{"name":"LPT².flac","size":8,"modified":1},
        {"name":"LPT³.mp3","size":8,"modified":1},
        {"name":"track&calc.mp3","size":8,"modified":1},{"name":"bad;name.mp3","size":8,"modified":1},
        {"name":"a`b.mp3","size":8,"modified":1},{"name":"a^b.wav","size":8,"modified":1},
        {"name":"a..b.mp3","size":8,"modified":1},{"name":"good.mp3","size":8,"modified":1}]}]=]
    result = scan()
    assert(result.ok and result.found == 1 and #imports() == 1 and imports()[1].path == ROOT .. '/Music Files/good.mp3')
    assert(decode(action_invoke('{"action":"extra-metadata.scan","game_id":7,"legacy_guid":"../../x"}')).error == 'missing_guid')
end)

test('a library scan pages forward, records failed enqueue, and distinguishes failed reads from skipped games', function()
    -- Initial enqueue failure must persist terminal failed state (never stuck on Running).
    denied = 'jobs.enqueue'
    assert(decode(library_sync('{}')).error == 'enqueue_failed')
    local status_text = decode(ui_resolve('{"slot":"settings.extra-metadata"}')).payload.rows[3].value
    assert(status_text ~= 'Running' and status_text:find('Failed', 1, true))
    denied = nil
    -- Normal paginated scan.
    library = function(p)
        if p.after_id == 0 then return '{"games":[{"id":3,"legacy_guid":null},{"id":7,"legacy_guid":"' .. GAME .. '"}],"has_more":true}' end
        return '{"games":[],"has_more":false}'
    end
    assert(decode(library_sync('{}')).queued and not calls['fs.read'])
    local queue = calls['jobs.enqueue']
    assert(decode(job_run(encode(queue[2]))).after == 7 and #queue == 3)
    local result = decode(job_run(encode(queue[3])))
    assert(result.ok and result.games == 1 and result.skipped == 1 and result.failed == 0 and result.found == 5)
    assert(queue[2].idempotency_key ~= queue[3].idempotency_key and queue[2].priority == 'background')
    -- Failed directory read must count as failed (NOT skipped!).
    library = function()
        return '{"games":[{"id":3,"legacy_guid":null},{"id":8,"legacy_guid":"' .. GAME2 .. '"}],"has_more":false}'
    end
    custom_reply = function(method, p)
        if method == 'fs.read' and p.path == 'games/' .. GAME2 then return '{"error":"io_error"}' end
    end
    library_sync('{}')
    local fail_res = decode(job_run(encode(queue[#queue])))
    assert(not fail_res.ok and fail_res.skipped == 1 and fail_res.failed == 1 and fail_res.games == 0)
    assert(store.last_scan.status == 'failed')
    local failed_ui = decode(ui_resolve('{"slot":"settings.extra-metadata"}')).payload.rows[3].value
    assert(failed_ui:find('Failed', 1, true))
    -- Final last_scan kv.set failure must fail scan_page cleanly.
    library = function() return '{"games":[],"has_more":false}' end
    library_sync('{}')
    custom_reply = function(method, p)
        if method == 'kv.set' and p.key == 'last_scan' then return '{"id":false}' end
    end
    assert(decode(job_run(encode(queue[#queue]))).error == 'state_failed')
    custom_reply = nil
    -- Split large page and unordered page check.
    library = function() return '{"games":[{"id":1,"legacy_guid":"' .. GAME .. '"},{"id":2,"legacy_guid":"' .. GAME .. '"}],"has_more":false}' end
    library_sync('{}')
    local split_job = queue[#queue]
    PAGE_FILES = 5
    assert(decode(job_run(encode(split_job))).after == 1 and queue[#queue].payload.found == 5)
    PAGE_FILES = 20
    library = function() return '{"games":[{"id":9},{"id":9}]}' end
    assert(decode(job_run(encode(split_job))).error == 'unordered_page')
end)

test('settings and context action are declarative', function()
    assert(decode(ui_resolve('{"slot":"game.context_actions"}')).payload.actions[1].label == 'Scan Extra Metadata')
    assert(decode(ui_resolve('{"slot":"settings.extra-metadata"}')).payload.rows[3].value == 'Never')
end)

-- Plain Lua has io and no step budget, so it can run the whole suite at once.
if io then
    for n in ipairs(tests) do run_test(n) end
    print('extra-metadata: ' .. passed .. ' passed')
end
